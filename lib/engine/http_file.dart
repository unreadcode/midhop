import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, listEquals;

import 'check.dart';
import 'environments.dart';
import 'graphql_request.dart';
import 'request_parts.dart';
import 'take.dart';
import 'upload.dart';

/// A request in a .http file, as it is written there: with its variables.
class Saved {
  const Saved({
    this.name = '',
    this.method = 'GET',
    required this.url,
    this.headers = '',
    this.body = '',
    this.http1 = false,
    this.takes = const [],
    this.checks = const [],
    this.files = false,
  });

  final String name, method, url;

  /// One field per line.
  final String headers;
  final String body;

  /// Whether the file asks for HTTP/1.1.
  final bool http1;

  /// What becomes a variable when the answer is there.
  final List<Take> takes;

  /// What the answer has to be like.
  final List<Check> checks;

  /// Whether a line such as "< ./photo.png" stands for that file. In what was
  /// captured it is only text.
  final bool files;

  /// What it is called in lists.
  String get label => name.isEmpty ? url : name;

  /// The same under another name, which is one line in the file.
  Saved named(String name) => Saved(
    name: name.replaceAll(RegExp(r'\s+'), ' ').trim(),
    method: method,
    url: url,
    headers: headers,
    body: body,
    http1: http1,
    takes: takes,
    checks: checks,
    files: files,
  );

  /// The same at another address.
  Saved at(String url) => Saved(
    name: name,
    method: method,
    url: url,
    headers: headers,
    body: body,
    http1: http1,
    takes: takes,
    checks: checks,
    files: files,
  );

  Saved taking(List<Take> takes) => Saved(
    name: name,
    method: method,
    url: url,
    headers: headers,
    body: body,
    http1: http1,
    takes: takes,
    checks: checks,
    files: files,
  );

  Saved checking(List<Check> checks) => Saved(
    name: name,
    method: method,
    url: url,
    headers: headers,
    body: body,
    http1: http1,
    takes: takes,
    checks: checks,
    files: files,
  );

  bool same(Saved o) =>
      name == o.name &&
      method == o.method &&
      url == o.url &&
      headers == o.headers &&
      _cutEnd(body) == _cutEnd(o.body) &&
      http1 == o.http1 &&
      listEquals(takes, o.takes) &&
      listEquals(checks, o.checks);
}

/// A body without the empty lines at its end, which a file cannot tell from
/// those before the next request.
String _cutEnd(String body) {
  final end = body.trimRight().length, line = body.indexOf('\n', end);
  return end == 0 ? '' : (line < 0 ? body : body.substring(0, line));
}

/// A request with its variables filled in.
class Ready extends Saved {
  const Ready({
    super.name,
    super.method,
    required super.url,
    super.headers,
    super.body,
    super.http1,
    this.pieces = const [],
  });

  /// The body instead, if files are in it.
  final List<Piece> pieces;

  Ready having(String headers) =>
      Ready(name: name, method: method, url: url, headers: headers, body: body, http1: http1, pieces: pieces);
}

/// The request holds something that the format has no way to write.
class NotStorable implements Exception {}

/// The request is not in the file any more, or not as it was.
class ChangedMeanwhile implements Exception {}

/// Variables that have no value.
class MissingVariables implements Exception {
  MissingVariables(this.names);
  final List<String> names;
}

/// Where a request is, in lines. [title] is that of the "###" or -1. The
/// request goes from [start] to [end], the section from [from] to [to].
typedef _Place = ({int title, int from, int start, int end, int to});

/// Requests as text, the way VS Code and the JetBrains editors keep them.
/// Changes leave alone whatever else is in the file.
class HttpFile {
  HttpFile._(this._lines, this._eol);

  factory HttpFile.parse(String text) {
    final eol = text.contains('\r\n') && !RegExp(r'(^|[^\r])\n').hasMatch(text) ? '\r\n' : '\n';
    final lines = text.split(eol);
    if (lines.first.startsWith('\ufeff')) lines.first = lines.first.substring(1);
    return HttpFile._(lines, eol).._read();
  }

  final List<String> _lines;
  final String _eol;
  final requests = <Saved>[];
  final _places = <_Place>[];
  final variables = <String, String>{};

  static final _variable = RegExp(r'^@([\w.-]+)\s*=\s*(.*)$');
  static final _name = RegExp(r'^(?:#|//)\s*@name[\s=]+(.+)$');
  static final _start = RegExp(r'^([A-Z][A-Z-]*)\s+(\S.*)$');

  /// A line about the answer, which ends the headers and the body.
  static final _answer = RegExp(r'^(?:> \{%|(?:<>|>>!?) \S|> \S+\.js\s*$)');
  static final _version = RegExp(r'\s+HTTP/(\d)(?:\.\d)?$');

  static bool _comment(String l) => l.startsWith('#') || l.startsWith('//');

  void _read() {
    var from = 0;
    for (var i = 1; i <= _lines.length; i++) {
      if (i < _lines.length && !_lines[i].startsWith('###')) continue;
      _section(from, i);
      from = i;
    }
  }

  void _section(int from, int to) {
    var i = from, name = '';
    final title = _lines[from].startsWith('###') ? from : -1;
    if (title >= 0) {
      name = _lines[i].replaceFirst(RegExp('^#+'), '').trim();
      i++;
    }
    for (; i < to; i++) {
      final l = _lines[i].trim();
      if (_variable.firstMatch(l) case final m?) {
        variables[m[1]!] = m[2]!.trim();
      } else if (l.startsWith('< {%')) {
        while (i < to - 1 && !_lines[i].contains('%}')) {
          i++;
        }
      } else if (_comment(l)) {
        if (name.isEmpty) name = _name.firstMatch(l)?[1]?.trim() ?? '';
      } else if (l.isNotEmpty) {
        break;
      }
    }
    if (i == to) return;

    final start = i;
    var url = _lines[i++].trim(), method = 'GET';
    if (_start.firstMatch(url) case final m?) (method, url) = (m[1]!, m[2]!);
    // A long address may go on in lines of its own.
    for (; i < to && RegExp(r'^\s+[?&/]').hasMatch(_lines[i]); i++) {
      url += _lines[i].trim();
    }
    final version = _version.firstMatch(url);
    if (version != null) url = url.substring(0, version.start);

    final headers = <String>[];
    for (; i < to && _lines[i].trim().isNotEmpty && !_answer.hasMatch(_lines[i]); i++) {
      if (!_comment(_lines[i])) headers.add(_lines[i].trim());
    }
    var end = i;
    if (i < to && _lines[i].trim().isEmpty) i++;
    final first = i;
    while (i < to && !_answer.hasMatch(_lines[i])) {
      i++;
    }
    while (i > first && _lines[i - 1].trim().isEmpty) {
      i--;
    }
    if (i > first) end = i;
    requests.add(
      Saved(
        name: name,
        method: method,
        url: url,
        headers: headers.join('\n'),
        body: _lines.sublist(first, i).join('\n'),
        http1: version?[1] == '1',
        takes: [
          for (final block in _handler.allMatches(_lines.sublist(end, to).join('\n')))
            for (final (take, _, _) in takesIn(block[1]!)) take,
        ],
        checks: [
          for (final block in _handler.allMatches(_lines.sublist(end, to).join('\n')))
            for (final (check, _, _) in checksIn(block[1]!)) check,
        ],
        files: true,
      ),
    );
    _places.add((title: title, from: from, start: start, end: end, to: to));
  }

  /// A script for the answer.
  static final _handler = RegExp(r'^> \{%(.*?)%\}', multiLine: true, dotAll: true);

  /// Whether the request at [index] has scripts that do more than take values.
  bool scripted(int index) {
    final p = _places[index];
    if (_lines.sublist(p.from, p.start).any((l) => l.trim().startsWith('< {%'))) return true;
    var more = false;
    final rest = _lines.sublist(p.end, p.to).join('\n').replaceAllMapped(_handler, (m) {
      var script = m[1]!;
      for (final (_, from, to) in takesIn(script).reversed) {
        script = script.replaceRange(from, to, '');
      }
      // Comments do nothing.
      script = script.replaceAll(RegExp(r'/\*.*?\*/|^\s*//[^\n]*$', multiLine: true, dotAll: true), '');
      if (script.trim().isNotEmpty) more = true;
      return '';
    });
    return more || RegExp(r'^> (\{%|\S+\.js\s*$)', multiLine: true).hasMatch(rest);
  }

  static List<String> _script(List<Take> takes, List<Check> checks) => [
    if (takes.isNotEmpty || checks.isNotEmpty) ...[
      '',
      '> {%',
      for (final t in takes) '    ${t.script}',
      for (final c in checks) '    ${c.script}',
      '%}',
    ],
  ];

  /// What follows a request, with other values to take from the answer. The
  /// rest of a script stays.
  static List<String> _retake(List<String> after, List<Take> takes) {
    if (!_handler.hasMatch(after.join('\n'))) return [..._script(takes, const []), ...after];
    return _rescript(after, (i, script) {
      for (final (_, from, to) in takesIn(script).reversed) {
        script = _cut(script, from, to);
      }
      return i == 0 ? _append(script, [for (final t in takes) t.script]) : script;
    });
  }

  /// The same with other checks. Those that stay keep their wording and place.
  static List<String> _recheck(List<String> after, List<Check> checks) {
    final blocks = [for (final m in _handler.allMatches(after.join('\n'))) checksIn(m[1]!)];
    if (blocks.isEmpty) return [..._script(const [], checks), ...after];
    // New ones go to the end of the script with the last one.
    final last = max(0, blocks.lastIndexWhere((b) => b.isNotEmpty));
    final edits = [for (final _ in blocks) <(int, int, String)>[]];
    const line = '\n    ';
    var next = 0; // of the new ones
    final gone = <(int, int, int)>[]; // since the last that stays
    void change(int to) {
      final scripts = [for (final c in checks.sublist(next, to)) c.script];
      for (final (i, (block, from, end)) in gone.indexed) {
        final here = i == gone.length - 1 ? scripts.skip(i) : scripts.skip(i).take(1);
        edits[block].add((from, end, here.join(line)));
      }
    }

    for (final (block, old) in blocks.indexed) {
      for (final (check, from, end) in old) {
        final at = checks.indexOf(check, next);
        if (at < 0) {
          gone.add((block, from, end));
          continue;
        }
        if (gone.isEmpty) {
          if (at > next) {
            edits[block].add((from, from, [for (final c in checks.sublist(next, at)) '${c.script}$line'].join()));
          }
        } else {
          change(at);
          gone.clear();
        }
        next = at + 1;
      }
    }
    final more = gone.isEmpty ? [for (final c in checks.skip(next)) c.script] : const <String>[];
    change(checks.length);
    return _rescript(after, (i, script) {
      for (final (from, to, text) in edits[i].reversed) {
        script = text.isEmpty ? _cut(script, from, to) : script.replaceRange(from, to, text);
      }
      return i == last ? _append(script, more) : script;
    });
  }

  /// A script without a statement, and without its line if there is nothing
  /// else in it.
  static String _cut(String script, int from, int to) {
    final start = script.substring(0, from).trimRight().length, end = script.indexOf('\n', to);
    final own =
        script.substring(start, from).contains('\n') &&
        script.substring(to, end < 0 ? script.length : end).trim().isEmpty;
    return script.replaceRange(own ? start : from, to, '');
  }

  static String _append(String script, List<String> statements) =>
      statements.isEmpty ? script : [script.trimRight(), for (final s in statements) '    $s', ''].join('\n');

  /// Changes the scripts in what follows a request. One that becomes empty goes.
  static List<String> _rescript(List<String> after, String Function(int i, String script) change) {
    var i = 0;
    final text = after.join('\n').replaceAllMapped(_handler, (m) {
      final script = change(i++, m[1]!);
      if (script == m[1]) return m[0]!;
      return script.trim().isEmpty
          ? '\x00'
          : '> {%$script${script.endsWith('\n') || script.endsWith(' ') ? '' : ' '}%}';
    });
    // Without the empty line before a script that is gone.
    final out = text
        .replaceAllMapped(RegExp(r'(^|\n)\n\x00\n'), (m) => m[1]!)
        .replaceAll(RegExp(r'\n?\x00'), '')
        .split('\n');
    // Something has to end the body, or a comment that follows would be sent.
    final next = out.where((l) => l.trim().isNotEmpty).firstOrNull;
    return next == null || _answer.hasMatch(next) ? out : ['', '> {%', '%}', ...out];
  }

  /// Fails if the text would be read as something else.
  static List<String> _write(Saved r) {
    final head = '${r.method} ${r.url}${r.http1 ? ' HTTP/1.1' : ''}', body = _cutEnd(r.body);
    final lines = [
      head,
      for (final l in r.headers.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
      if (body.isNotEmpty) ...['', ...body.split('\n')],
    ];
    final back = HttpFile._(lines, '\n').._read();
    final headers = lines.skip(1).takeWhile((l) => l.isNotEmpty).join('\n');
    if (back.requests.length != 1 ||
        back.requests.single.method != r.method ||
        back.requests.single.url != r.url ||
        back.requests.single.http1 != r.http1 ||
        back.requests.single.headers != headers ||
        back.requests.single.body != body) {
      throw NotStorable();
    }
    return lines;
  }

  static String _title(String name) => '### ${name.replaceAll(RegExp(r'\s+'), ' ').trim()}'.trim();

  String _text(List<String> lines) => lines.join(_eol);

  /// The file with one more request at its end.
  String add(Saved r) => addAll([r]);

  /// The file with more requests at its end.
  String addAll(List<Saved> all) {
    final out = [..._lines];
    for (final r in all) {
      _add(out, r);
    }
    return _text(out);
  }

  /// The files that the body of a request names, or the query in it.
  static List<String> _named(Saved r) =>
      r.method == graphqlMethod ? filesIn('', splitGraphQL(r.body).$1) : filesIn(r.headers, r.body);

  static void _add(List<String> before, Saved r) {
    if (r.takes.any((t) => !t.valid) || r.checks.any((c) => !c.valid)) throw NotStorable();
    final files = _named(r);
    // Meant literally, or as seen from another file.
    if (files.isNotEmpty && !r.files || files.any((f) => !isAbsolutePath(f))) throw NotStorable();
    while (before.isNotEmpty && before.last.trim().isEmpty) {
      before.removeLast();
    }
    before.addAll([if (before.isNotEmpty) '', _title(r.name), ..._write(r), ..._script(r.takes, r.checks), '']);
  }

  /// The lines of a request that was [old]. They stay as they are if only what
  /// follows them changes, or else the comments between the headers do.
  List<String> _rewrite(_Place p, Saved old, Saved r) {
    if (r.method == old.method &&
        r.url == old.url &&
        r.headers == old.headers &&
        _cutEnd(r.body) == old.body &&
        r.http1 == old.http1) {
      return _lines.sublist(p.start, p.end);
    }
    final out = _write(r), blank = out.indexOf(''), end = blank < 0 ? out.length : blank;
    var i = p.start + 1, at = 1;
    while (i < p.end && RegExp(r'^\s+[?&/]').hasMatch(_lines[i])) {
      i++;
    }
    final head = out.sublist(0, end);
    for (; i < p.end && _lines[i].trim().isNotEmpty; i++, at++) {
      if (_comment(_lines[i])) head.insert(min(at, head.length), _lines[i]);
    }
    return [...head, ...out.sublist(end)];
  }

  /// The file with the request at [index] changed.
  String replace(int index, Saved r) {
    final p = _places[index], old = requests[index], named = r.name != old.name;
    final after = _lines.sublist(p.end, p.to);
    if (!r.files && _named(r).isNotEmpty) throw NotStorable();
    if (!listEquals(r.takes, old.takes) && r.takes.any((t) => !t.valid)) throw NotStorable();
    final recheck = !listEquals(r.checks, old.checks);
    if (recheck && r.checks.any((c) => !c.valid)) throw NotStorable();
    final script = listEquals(r.takes, old.takes) ? after : _retake(after, r.takes);
    // Without a title, a new one goes above all that is written for the request.
    var title = p.title >= 0 ? p.title : p.from;
    while (p.title < 0 &&
        title < p.start &&
        (_lines[title].trim().isEmpty || _variable.hasMatch(_lines[title].trim()))) {
      title++;
    }
    final own = _rewrite(p, old, r), rest = recheck ? _recheck(script, r.checks) : script;
    // Without a body, other programs would take a line about the answer for a
    // header.
    bool runsOn(List<String> own, List<String> rest) =>
        own.every((l) => l.trim().isNotEmpty) &&
        rest.isNotEmpty &&
        rest.first.trim().isNotEmpty &&
        !rest.first.startsWith('> {%');
    final close = runsOn(own, rest) && !runsOn(_lines.sublist(p.start, p.end), after);
    final text = _text([
      ..._lines.sublist(0, title),
      if (named) _title(r.name) else if (p.title >= 0) _lines[p.title],
      ..._lines.sublist(p.title >= 0 ? title + 1 : title, p.start),
      ...own,
      if (close) '',
      ...rest,
      ..._lines.sublist(p.to),
    ]);
    // The end of a script of one's own may be such that nothing can follow.
    final all = HttpFile.parse(text).requests, back = all.elementAtOrNull(index);
    if (back == null ||
        all.length != requests.length ||
        back.method != r.method ||
        back.url != r.url ||
        back.headers !=
            [
              for (final l in r.headers.split('\n'))
                if (l.trim().isNotEmpty) l.trim(),
            ].join('\n') ||
        back.body != _cutEnd(r.body) ||
        !listEquals(back.takes, r.takes) ||
        !listEquals(back.checks, r.checks)) {
      throw NotStorable();
    }
    return text;
  }

  /// The file without the request at [index]. Variables stay, because others
  /// may use them.
  String remove(int index) {
    final p = _places[index];
    final kept = [
      for (final l in _lines.sublist(p.from, p.start))
        if (_variable.hasMatch(l.trim())) l,
    ];
    return _text([
      ..._lines.sublist(0, p.from),
      // Or they would end up in the body before.
      if (kept.isNotEmpty) ...[if (p.title >= 0) '###', ...kept, ''],
      ..._lines.sublist(p.to),
    ]);
  }

  /// The file with the request at [from] moved to the place [to]. What is above
  /// a request moves along, and variables count wherever they are.
  String reorder(int from, int to) {
    final order = [for (var i = 0; i < requests.length; i++) i];
    order.insert(to, order.removeAt(from));
    final out = <String>[];
    var at = 0;
    for (final (i, p) in _places.indexed) {
      out.addAll(_lines.sublist(at, p.from)); // sections without a request
      final q = _places[order[i]], own = _lines.sublist(q.from, q.to);
      if (q.title < 0) out.add('###');
      out.addAll(own);
      if (own.last.trim().isNotEmpty) out.add('');
      at = p.to;
    }
    return _text([...out, ..._lines.sublist(at)]);
  }

  /// The file with a copy of the request at [index] right after it, called
  /// [name]. Variables count in the whole file, and what other editors call
  /// the request is only for one, so these are not repeated.
  String duplicate(int index, String name) {
    final p = _places[index];
    return _text([
      ..._lines.sublist(0, p.to),
      if (_lines[p.to - 1].trim().isNotEmpty) '',
      ..._block(index, name, copy: true),
      ..._lines.sublist(p.to),
    ]);
  }

  /// The file with a request of [other] at its end, along with the comments and
  /// scripts that are written for it there.
  String take(HttpFile other, int index) {
    final r = other.requests[index], end = <String>[];
    _add(end, r); // fails if it cannot be in another file
    final out = [..._lines];
    while (out.isNotEmpty && out.last.trim().isEmpty) {
      out.removeLast();
    }
    final block = other._block(index, r.name);
    while (block.last.trim().isEmpty) {
      block.removeLast();
    }
    return _text([...out, if (out.isNotEmpty) '', ...block, '']);
  }

  /// All that is written for a request, under the title [name]. Variables are
  /// left out, because they are there for the whole file. A name in a comment
  /// is for other editors, and a [copy] cannot have the same.
  List<String> _block(int index, String name, {bool copy = false}) {
    final p = _places[index], above = <String>[];
    var script = false;
    for (final l in _lines.sublist(p.title >= 0 ? p.title + 1 : p.from, p.start)) {
      if (!script && (_variable.hasMatch(l.trim()) || copy && _name.hasMatch(l.trim()))) continue;
      if (l.trim().isEmpty && above.isEmpty) continue;
      if (l.trim().startsWith('< {%')) script = true;
      if (l.contains('%}')) script = false;
      above.add(l);
    }
    return [_title(name), ...above, ..._lines.sublist(p.start, p.to)];
  }

  static final _use = RegExp(r'\{\{\s*([^{}]+?)\s*\}\}');

  static final _shared = RegExp(r'^\$shared\s+(\S+)$');

  /// Puts in the values of variables: from the environment that was [chosen],
  /// else from the file, else from what is [shared] by all environments. Those
  /// without one stay, and go to [missing]. To only [show] the text, the ones
  /// that differ each time stay, too.
  String fill(
    String text,
    Set<String> missing, {
    Map<String, String> chosen = const {},
    Map<String, String> shared = const {},
    bool show = false,
    int depth = 0,
  }) => text.replaceAllMapped(_use, (m) {
    final name = m[1]!, common = _shared.firstMatch(name)?[1];
    final value = common != null ? shared[common] : chosen[name] ?? variables[name] ?? shared[name];
    if (name.startsWith(r'$') && common == null) {
      if (_dynamic(name) case final value?) return show ? m[0]! : value;
    } else if (value != null && depth < 10) {
      return fill(value, missing, chosen: chosen, shared: shared, show: show, depth: depth + 1);
    }
    missing.add(name);
    return m[0]!;
  });

  static String? _dynamic(String name) {
    final random = Random.secure(), now = DateTime.now().toUtc(), words = name.split(RegExp(r'\s+'));
    switch (words.first) {
      case r'$guid' || r'$uuid' || r'$random.uuid':
        final b = [for (var i = 0; i < 16; i++) random.nextInt(256)];
        b[6] = b[6] & 0x0f | 0x40;
        b[8] = b[8] & 0x3f | 0x80;
        final hex = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
        return [(0, 8), (8, 12), (12, 16), (16, 20), (20, 32)].map((p) => hex.substring(p.$1, p.$2)).join('-');
      case r'$timestamp' when words.length == 1:
        return '${now.millisecondsSinceEpoch ~/ 1000}';
      case r'$isoTimestamp':
        return now.toIso8601String();
      case r'$randomInt':
        final from = words.length == 3 ? int.tryParse(words[1]) : 0;
        final to = words.length == 3 ? int.tryParse(words[2]) : 1000;
        if (from == null || to == null || to <= from || to - from > 1 << 32) return null;
        return '${from + random.nextInt(to - from)}';
    }
    return null;
  }

  /// The request as it is to be sent. [directory] is that of the file. In a
  /// body, a name without a value may well be meant literally. If the parts of a
  /// [graphql] request are known, they are not looked for in the body.
  Future<Ready> ready(
    Saved r,
    String directory, {
    Map<String, String> chosen = const {},
    Map<String, String> shared = const {},
    (String query, String variables)? graphql,
  }) async {
    final missing = <String>{};
    String fill(String text, Set<String> missing) => this.fill(text, missing, chosen: chosen, shared: shared);
    final url = fill(r.url, missing), headers = fill(r.headers, missing);
    if (r.method == graphqlMethod && !isSocketUrl(url)) {
      var (query, variables) = graphql ?? splitGraphQL(r.body);
      final named = r.files ? filesIn('', query.trimRight()) : const <String>[];
      if (named.isNotEmpty) fill(named.single, missing);
      if (missing.isNotEmpty) throw MissingVariables(missing.toList());
      if (named.isNotEmpty) {
        final read = bodyToSend(
          '',
          query.trimRight(),
          files: true,
          directory: directory,
          fill: (s) => fill(s, {}),
          path: (s) => fill(s, {}),
        );
        query = [for (final p in read.pieces) p.file.isEmpty ? p.text : File(p.file).readAsStringSync()].join();
      }
      final out = graphqlToSend(headers, query, variables, fill: (s) => fill(s, {}), literal: named.isNotEmpty);
      return Ready(
        name: r.name,
        method: 'POST',
        url: url,
        headers: encodeBasic(out.headers),
        body: out.body,
        http1: r.http1,
      );
    }
    if (r.files) {
      for (final f in filesIn(headers, r.body)) {
        fill(f, missing);
      }
    }
    if (missing.isNotEmpty) throw MissingVariables(missing.toList());
    final out = bodyToSend(
      headers,
      r.body,
      files: r.files,
      directory: directory,
      fill: (s) => fill(s, {}),
      path: (s) => fill(s, {}),
    );
    return Ready(
      name: r.name,
      method: r.method,
      url: url,
      headers: encodeBasic(out.headers),
      body: textOf(out.pieces),
      http1: r.http1,
      pieces: piecesWithFiles(out.pieces),
    );
  }
}

/// Writes a file and does what comes [then]. If either fails, the file is as it
/// was before.
void writeOrRestore(File file, String text, [void Function()? then]) {
  final old = file.existsSync() ? file.readAsBytesSync() : null;
  try {
    file.writeAsStringSync(text, flush: true);
    then?.call();
  } on Object {
    try {
      if (old != null) {
        file.writeAsBytesSync(old, flush: true);
      } else if (file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException catch (e) {
      debugPrint('restore: $e'); // the first problem is the one to tell
    }
    rethrow;
  }
}

/// A file [before] and [after] a change of the request at the place [at], and
/// at which [place] each request is then, or null if it is not there any more.
class Change {
  const Change(this.before, this.after, this.at, this.place);

  final HttpSource before, after;
  final int at;
  final int? Function(int) place;
}

/// A file and what is in it, or why it cannot be read. These are small, so
/// they are read and written in one go.
class HttpSource {
  HttpSource(this.path, this.file, [this.error = '']);

  final String path, error;
  final HttpFile file;

  /// Counts how often a file was changed, for whoever shows one.
  static final saved = ValueNotifier(0);

  static Future<HttpSource> load(String path, {bool mayMiss = false}) async => read(path, mayMiss: mayMiss);

  static HttpSource read(String path, {bool mayMiss = false}) {
    final empty = HttpFile.parse('');
    try {
      if (mayMiss && !File(path).existsSync()) return HttpSource(path, empty);
      return HttpSource(path, HttpFile.parse(utf8.decode(File(path).readAsBytesSync())));
    } on FileSystemException catch (e) {
      return HttpSource(path, empty, e.osError?.message ?? e.message);
    } on FormatException {
      return HttpSource(path, empty, 'UTF-8');
    }
  }

  /// The request as it is to be sent, with the values that [environment] has
  /// now. None is chosen if that is empty.
  Future<Ready> ready(Saved r, [String environment = '', (String, String)? graphql]) async {
    final (:chosen, :shared) = _values(environment);
    return file.ready(r, File(path).absolute.parent.path, chosen: chosen, shared: shared, graphql: graphql);
  }

  /// The same for a message. As in a body, a name without a value stays.
  String readyMessage(String text, [String environment = '']) {
    final (:chosen, :shared) = _values(environment);
    return file.fill(text, {}, chosen: chosen, shared: shared);
  }

  ({Map<String, String> chosen, Map<String, String> shared}) _values(String environment) {
    final all = Environments.near(path);
    if (all.bad.isNotEmpty) throw BadEnvironments(all.bad);
    return (chosen: environment.isEmpty ? const {} : all.values(environment), shared: all.values(Environments.shared));
  }

  /// Moves a request within the file, if that is still as it was.
  Future<Change> reorder(int from, int to) async {
    final now = await load(path), all = now.file.requests, seen = file.requests;
    if (now.error.isNotEmpty) throw FileSystemException(now.error, path);
    if (all.length != seen.length || [for (var i = 0; i < all.length; i++) all[i].same(seen[i])].contains(false)) {
      throw ChangedMeanwhile();
    }
    final order = [for (var i = 0; i < all.length; i++) i];
    order.insert(to, order.removeAt(from));
    return now._write(from == to ? null : now.file.reorder(from, to), from, order.indexOf);
  }

  /// Adds requests to the file as it is now, all or none, along with what comes
  /// [then].
  Future<void> addAll(List<Saved> all, [void Function()? then]) async {
    final now = await load(path, mayMiss: true);
    if (now.error.isNotEmpty) throw FileSystemException(now.error, path);
    writeOrRestore(File(path), now.file.addAll(all), then);
    saved.value++;
  }

  /// Writes what the file has after a change.
  Change _write(String? text, int at, int? Function(int) place) {
    if (text == null) return Change(this, this, at, place);
    File(path).writeAsStringSync(text, flush: true);
    saved.value++;
    return Change(this, HttpSource(path, HttpFile.parse(text)), at, place);
  }

  /// Where the request [r] of this file is [now], or null if that cannot be
  /// told. Equal ones are told apart by their order.
  int? placeIn(HttpSource now, Saved r) {
    List<int> equal(List<Saved> all) => [
      for (final (i, o) in all.indexed)
        if (o.same(r)) i,
    ];
    final here = equal(file.requests), there = equal(now.file.requests);
    final i = file.requests.indexOf(r), nth = here.indexOf(i);
    if (nth >= 0 && here.length == there.length) return there[nth];
    if (there.contains(i)) return i;
    return here.length > 1 && nth >= 0 ? null : there.firstOrNull;
  }

  int _find(HttpSource now, Saved old) => placeIn(now, old) ?? (throw ChangedMeanwhile());

  /// Puts a copy of a request right after it, under a name that is free.
  Future<Change> duplicate(Saved r) async {
    final now = await load(path);
    if (now.error.isNotEmpty) throw FileSystemException(now.error, path);
    final i = _find(now, r), names = {for (final o in now.file.requests) o.label};
    // After "List 2" comes "List 3", but "Error 404" may just be called so.
    var base = r.label;
    final counted = RegExp(r'^(.+) \d+$').firstMatch(base)?[1];
    if (names.contains(counted)) base = counted!;
    var n = 2;
    while (names.contains('$base $n')) {
      n++;
    }
    return now._write(now.file.duplicate(i, '$base $n'), i, (p) => p > i ? p + 1 : p);
  }

  static int? Function(int) _without(int i) =>
      (p) => p == i ? null : (p > i ? p - 1 : p);

  /// Moves a request that was read to the end of the file [to].
  Future<Change> move(Saved r, String to) async {
    final now = await load(path), other = await load(to, mayMiss: true);
    for (final s in [now, other]) {
      if (s.error.isNotEmpty) throw FileSystemException(s.error, s.path);
    }
    final i = _find(now, r), text = other.file.take(now.file, i);
    // Twice is better than not at all.
    File(to).writeAsStringSync(text, flush: true);
    return now._write(now.file.remove(i), i, _without(i));
  }

  /// Changes the file as it is now, not as it was when it was read. [old] is
  /// the request to replace, or to remove if [to] is null; without it, [to] is
  /// added.
  Future<Change> change({Saved? old, Saved? to}) async {
    final now = await load(path, mayMiss: true);
    if (now.error.isNotEmpty) throw FileSystemException(now.error, path);
    final i = old == null ? now.file.requests.length : _find(now, old);
    final text = old == null
        ? now.file.add(to!)
        : to == null
        ? now.file.remove(i)
        : now.file.replace(i, to);
    return now._write(text, i, to == null ? _without(i) : (p) => p);
  }
}
